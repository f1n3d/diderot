#!/usr/bin/env python3
"""The areas of the UI tests: Tools/uitest_areas.py <area> prints its tests as ONLY takes them (Tools/run-uitests.sh).

--check fails unless every test is in one area besides "schnell", and every name here is a test: a test in none ran only
with the whole suite, before a release (test82, November to December 2026)."""
import re, sys
from pathlib import Path

# A class (all its tests) or a test of one, as Class/test.
AREAS = {
    # The ten core tests, each in its own area too.
    "schnell": [
        "EditorUITests/test1_TapParagraphTypeAndBold",
        "EditorUITests/test5_ReturnAndBackspace",
        "EditorUITests/test6_CreatePageFromSpace",
        "EditorUITests/test8_TableInsertRow",
        "EditorUITests/test9_SlashCommandQuote",
        "EditorUITests/test42_EditAfterReturningToPage",
        "HomeUITests/test19_SearchTabShowsHomeThenResults",
        "HomeUITests/test50_TrashConfirmationAtRow",
        "BaseUITests/test22_BasePageFromTree",
        "BaseUITests/test25_BaseKanbanColumnsAndCard",
    ],
    "editor": [
        "EditorUITests/test1_TapParagraphTypeAndBold",
        "EditorUITests/test2_AddParagraphTypeAndBold",
        "EditorUITests/test3_TapListItemAndType",
        "EditorUITests/test4_NavigateAndEdit",
        "EditorUITests/test5_ReturnAndBackspace",
        "EditorUITests/test87_ReturnAtLineStartKeepsText",
        "EditorUITests/test10_MentionPage",
        "EditorUITests/test14_LongTypingKeepsCaretVisible",
        "EditorUITests/test15_ToolbarActions",
        "EditorUITests/test16_ExitListKeepsKeyboard",
        "EditorUITests/test17_BackspaceAfterTableKeepsKeyboard",
        "EditorUITests/test59_ReturnKeepsPagePosition",
        "EditorUITests/test60_NewItemStartsWithCapital",
        "EditorUITests/test61_VoiceOverEditsInTheBlock",
        "EditorUITests/test42_EditAfterReturningToPage",
        "EditorUITests/test44_BackspaceJoinsListItems",
        "EditorUITests/test88_TrashDeletesListItem",
        "EditorUITests/test90_BackspaceLeavesCodeAndList",
        "EditorUITests/test92_IndentAndOutdentListItems",
        "EditorUITests/test93_BackspaceLeavesQuoteCalloutAndToggle",
        "EditorUITests/test117_BackspaceRemovesTheBlockBefore",
        "EditorUITests/test94_MarkdownMarksTurnLines",
        "EditorUITests/test129_TypingGoesOnThroughReturn",
        "EditorUITests/test95_FormatMenuOffersOnlyKeptFormats",
        "EditorUITests/test96_EmptyLineShowsPlaceholder",
        "EditorUITests/test97_AlignAndIndentParagraph",
        "EditorUITests/test98_TextAndHighlightColors",
        "EditorUITests/test99_HardwareKeysAsOnTheWeb",
        "EditorUITests/test100_ArrowsMoveBetweenBlocks",
        "EditorUITests/test101_SystemUndoThroughTheHistory",
        "EditorUITests/test102_NestedReturnAndBackspaceAfterList",
        "EditorUITests/test104_ToggleKeyWrapsTheLine",
        "EditorUITests/test52_TapPlacesCaret",
        "EditorUITests/test53_TableCellGrows",
        "EditorUITests/test68_CalloutGrowsWithItsText",
        "EditorUITests/test54_EmptyItemSplitsList",
        "EditorUITests/test55_HeadingLeavesList",
        "EditorUITests/test56_EmptyLineLeavesQuote",
        "EditorUITests/test74_PastePageLink",
        "EditorUITests/test83_PasteLines",
        "EditorUITests/test75_LongPressWhileEditingBelongsToTheText",
        "EditorUITests/test58_NewerServerOpensPagesReadOnly",
        "EditorUITests/test106_PageShowsTheEngineAsAVisiblePage",
    ],
    "bloecke": [
        "EditorUITests/test7_DragBlock",
        "EditorUITests/test91_ListItemsMoveAndDuplicateAlone",
        "EditorUITests/test8_TableInsertRow",
        "EditorUITests/test80_TableToolbar",
        "EditorUITests/test9_SlashCommandQuote",
        "EditorUITests/test13_TableRowsCentered",
        "EditorUITests/test34_InsertMenuListsWebCommands",
        "EditorUITests/test35_InlineCommands",
        "EditorUITests/test36_BlockCommands",
        "EditorUITests/test37_Columns",
        "EditorUITests/test38_SyncedBlocks",
        "EditorUITests/test39_PlusMenusAndDatabase",
        "EditorUITests/test40_CodeBlockLanguage",
        "EditorUITests/test63_SwitchBetweenTextAndCode",
        "EditorUITests/test89_KeyboardBarDeletesListAndCode",
        "EditorUITests/test116_BlocksInACalloutDeleteOnTheirOwn",
        "EditorUITests/test118_ImageMenu",
        "EditorUITests/test119_VideoAndDiagramMenus",
        "EditorUITests/test120_FileAndEmbedMenus",
        "EditorUITests/test121_LineListAndCardMenus",
        "EditorUITests/test122_ContainerActionsInTheKeyboardBar",
        "EditorUITests/test123_BoxActionsInTheKeyboardBar",
        "EditorUITests/test124_FormulaEditorAndYouTubeMenu",
        "EditorUITests/test125_SlashInATableCell",
        "EditorUITests/test126_EmptyToggleAndColumnsGo",
        "EditorUITests/test128_EmptyTabsAndTableGo",
        "EditorUITests/test127_TheBarAsksWhereItIsEachTime",
        "EditorUITests/test41_ToggleContent",
        "EditorUITests/test43_ReturnInToggleTitle",
        "EditorUITests/test45_CollapseToggle",
        "EditorUITests/test46_EditAfterOpeningEmbed",
        "EditorUITests/test69_Tabs",
        "EditorUITests/test73_TabDrag",
        "EditorUITests/test70_SubpagesSort",
        "EditorUITests/test72_PasteIntegrationLink",
        "EditorUITests/test84_PreviewStaysOpenWhenABlockComesInAbove",
        "EditorUITests/test103_CalloutIcon",
        "EditorUITests/test109_Dates",
        "EditorUITests/test113_ColumnOrderOfDocmost0981",
    ],
    "seiten": [
        "EditorUITests/test6_CreatePageFromSpace",
        "EditorUITests/test11_TreeDragToTop",
        "EditorUITests/test79_TreeDropZones",
        "EditorUITests/test32_FindOnPage",
        "EditorUITests/test107_FindCentersAMatchDeepInALongList",
        "EditorUITests/test108_FindAsksAgainForABlockThatWasntBuilt",
        "EditorUITests/test33_Comments",
        "EditorUITests/test105_ShowOnPageAboveTheKeyboard",
        "EditorUITests/test64_LinksLeaveTheAppAsInABrowser",
        "EditorUITests/test66_WebLayoutStaysOnThePage",
        "EditorUITests/test67_WebEditorStaysOnTheServer",
        "EditorUITests/test49_HistoryVersionShowsImage",
        "EditorUITests/test82_HistoryVersionShowsNoCommentLinks",
        "EditorUITests/test81_ImageViewer",
        "EditorUITests/test62_PageEditableWhenBackOnline",
        "EditorUITests/test71_CommentLink",
        "EditorUITests/test76_PresentationMode",
        "EditorUITests/test77_PageAttachments",
        "EditorUITests/test78_Templates",
        "EditorUITests/test110_TemplateFields",
        "EditorUITests/test111_PageCover",
        "EditorUITests/test85_AppendNoteKeptAcrossLaunches",
        "EditorUITests/test86_AppendNoteRefusedOnAPageWithFootnotes",
        "HomeUITests",
    ],
    "datenbanken": [
        "BaseUITests",
    ],
    "server": [
        "ServerUITests",
    ],
}


def tests():
    """Every UI test in DiderotUITests, as Class/test, but the App Store's screenshots (Tools/screenshots.sh)."""
    found = []
    for file in sorted(Path(__file__).parent.parent.glob("DiderotUITests/*.swift")):
        name = None
        for line in file.read_text().splitlines():
            if match := re.search(r"\bclass (\w+): XCTestCase", line):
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


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        wrong = problems(AREAS, tests())
        sys.exit("\n".join(["Tools/uitest_areas.py:"] + wrong) if wrong else 0)
    if len(sys.argv) != 2 or sys.argv[1] not in AREAS:
        sys.exit(f"Unknown AREA {' '.join(sys.argv[1:])!r}: {', '.join(AREAS)}")
    print(",".join(AREAS[sys.argv[1]]))
