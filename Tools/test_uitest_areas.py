#!/usr/bin/env python3
"""Tests of the choice of UI tests by changed files (Tools/uitest_areas.py). Tools/check-project.sh runs them."""
import unittest

from uitest_areas import AREAS, called_for


class CalledFor(unittest.TestCase):
    def chosen(self, *paths):
        return called_for(paths)[0]

    def test_a_feature_calls_for_its_class(self):
        self.assertEqual(self.chosen("Diderot/Features/Bases/BaseView.swift"), ["BaseUITests"])

    def test_the_first_entry_counts(self):
        self.assertEqual(self.chosen("Diderot/Features/Page/PageFind.swift"), ["PageUITests"])
        self.assertIn("TypingUITests", self.chosen("Diderot/Features/Page/DocumentModel.swift"))

    def test_shared_files_call_for_every_class_that_covers_them(self):
        for name in ("SlashMenuUITests", "BlockMenuUITests", "TableUITests", "TypingUITests"):
            self.assertIn(name, self.chosen("Diderot/Features/Page/InsertCommands.swift"))
        self.assertIn("HomeUITests", self.chosen("Diderot/Features/Writing/ContentChanges.swift"))

    def test_an_unknown_file_calls_for_every_test(self):
        self.assertIsNone(self.chosen("README.md", "Diderot/App/AppSession.swift"))
        self.assertIsNone(self.chosen("DiderotUITests/EditorTestCase.swift"))

    def test_text_and_unit_tests_call_for_none(self):
        self.assertEqual(self.chosen("README.md", "DiderotTests/BaseDateTests.swift"), [])

    def test_a_changed_test_class_calls_for_itself(self):
        self.assertEqual(self.chosen("DiderotUITests/TableUITests.swift"), ["TableUITests"])

    def test_a_test_goes_with_its_class(self):
        chosen = self.chosen("Tools/run-uitests.sh", "Diderot/Features/Bases/BaseView.swift")
        self.assertIn("BaseUITests", chosen)
        self.assertNotIn("BaseUITests/test22_BasePageFromTree", chosen)
        self.assertIn(AREAS["schnell"][0], chosen)


if __name__ == "__main__":
    unittest.main()
