#!/usr/bin/env python3
"""Tests of what the UI tests' server checks and test data share (Tools/uitest_checks.py), without a Docmost instance.
Tools/check-project.sh runs them."""
import contextlib
import io
import unittest
from unittest import mock

import uitest_checks
from uitest_checks import at_least, lines_of, ran, text


class Shared(unittest.TestCase):
    def test_ran(self):
        self.assertTrue(ran("PageUITests/test33_Comments", []))
        self.assertTrue(ran("PageUITests/test33_Comments", ["PageUITests"]))
        self.assertFalse(ran("PageUITests/test33_Comments", ["PageUITests/test3"]))
        self.assertTrue(ran("BaseUITests", ["BaseUITests/test22_BasePageFromTree"]))
        self.assertFalse(ran("BaseUITests", ["PageUITests"]))

    def test_at_least(self):
        self.assertTrue(at_least("0.98.1", 0, 97))
        self.assertTrue(at_least("0.98.1", 0, 98, 1))
        self.assertFalse(at_least("0.98.0", 0, 98, 1))
        self.assertFalse(at_least("", 0, 97))

    def test_text_and_lines(self):
        line = {"type": "paragraph", "content": [{"type": "text", "text": "a"}, {"type": "hardBreak"}, {"type": "text", "text": "b"}]}
        self.assertEqual(text(line), "ab")
        self.assertEqual(lines_of([line, {"type": "table"}, {"type": "paragraph"}]), ["ab", "table"])

    def test_typing_through_return(self):
        """test129's lines on the page: its check reads the list only once the paragraphs before it are right."""
        def block(kind, *content):
            return {"type": kind, "content": [{"type": "text", "text": c} if isinstance(c, str) else c for c in content]}

        stamp = "123456"
        page = [block("paragraph", line) for line in ("Eins" + stamp, "Zwei" + stamp, "Drei12345x")]
        page.append(block("bulletList", *[block("listItem", block("paragraph", item + stamp)) for item in ("Punkt", "Noch")]))
        page.append(block("details", block("detailsSummary", "Kopf" + stamp), block("detailsContent", block("paragraph", "Bauch" + stamp))))
        with mock.patch.object(uitest_checks, "session"):
            run = uitest_checks.Run("page", stamp, "0.98.2", "", "2026-12-22")
        run.contents["page"] = {"type": "doc", "content": page}
        found = [ok for test, _, ok in uitest_checks.typed_text(run) if test.endswith("test129_TypingGoesOnThroughReturn")]
        self.assertEqual(found, [True])

    def test_a_check_that_breaks_fails_the_run_and_the_others_go_on(self):
        def broken(run):
            yield "A/test1_X", "first", True
            raise KeyError("gone")

        def whole(run):
            yield "A/test2_Y", "second", True

        output = io.StringIO()
        with mock.patch.object(uitest_checks, "CHECKS", [broken, whole]), mock.patch.object(uitest_checks, "session"), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(uitest_checks.main("page", "123456", "0.98.2", "", "2026-12-22"), 2)
        self.assertIn("first", output.getvalue())
        self.assertIn("second", output.getvalue())


if __name__ == "__main__":
    unittest.main()
